//
//  ReaderTranslationTests.swift
//  EhPandaTests
//

import Kingfisher
import Translation
import UIKit
import XCTest
@testable import EhPanda

final class ReaderTranslationTests: XCTestCase {
    private let page = ReaderTranslationPage(
        url: URL(fileURLWithPath: "/test/page.png"), revision: UUID(), sourceHint: "ja", target: "zh-Hans"
    )

    func testBalloonsAndVerticalReadingOrder() throws {
        let lines = [
            ReaderTextBlock(text: "世界", rect: .init(x: 0.54, y: 0.2, width: 0.05, height: 0.2), vertical: true),
            ReaderTextBlock(text: "こんにちは", rect: .init(x: 0.61, y: 0.18, width: 0.05, height: 0.3), vertical: true),
            ReaderTextBlock(text: "別", rect: .init(x: 0.05, y: 0.2, width: 0.05, height: 0.2), vertical: true),
            ReaderTextBlock(text: "next", rect: .init(x: 0.1, y: 0.72, width: 0.2, height: 0.05)),
            ReaderTextBlock(text: "page", rect: .init(x: 0.1, y: 0.79, width: 0.2, height: 0.05))
        ]
        let blocks = ReaderTextBlock.grouped(lines)
        XCTAssertEqual(blocks.map(\.text), ["next page", "こんにちは世界", "別"])
        XCTAssertEqual(blocks[1].rect, lines[0].rect.union(lines[1].rect))
        XCTAssertEqual(ReaderTranslationPage.languageID("zh-Hant-TW"), "zh-Hant")
        XCTAssertEqual(ReaderTranslationPage.languageID("zh-CN"), "zh-Hans")
        XCTAssertEqual(ReaderTranslationPage.languageID("en-US"), "en")
    }

    func testResponseAssociationDoesNotDependOnBatchOrder() {
        let input = [
            ReaderTextBlock(text: "空", rect: CGRect(x: 0, y: 0, width: 0.1, height: 0.1)),
            ReaderTextBlock(text: "海", rect: CGRect(x: 0.5, y: 0.5, width: 0.2, height: 0.1))
        ]
        let batch = ReaderTranslationBatch(page: page, source: "ja", blocks: input)
        let result = batch.translatedBlocks(from: [
            .init(sourceLanguage: .init(identifier: "ja"), targetLanguage: .init(identifier: page.target),
                  sourceText: "海", targetText: "大海", clientIdentifier: "1"),
            .init(sourceLanguage: .init(identifier: "ja"), targetLanguage: .init(identifier: page.target),
                  sourceText: "空", targetText: "天空", clientIdentifier: "0")
        ])
        XCTAssertEqual(result.map(\.rect), input.reversed().map(\.rect))
        XCTAssertEqual(result.map(\.text), ["大海", "天空"])
    }

    func testDialogueNormalizationAndLanguageOverrides() {
        XCTAssertEqual(ReaderTextBlock.normalized("  今 日 は \n 良い天気 です。"), "今日は良い天気です。")
        XCTAssertEqual(ReaderTextBlock.normalized("New   York  City"), "New York City")
        let japanese = ReaderTextBlock(text: "これから出かけよう。", rect: .zero)
        let korean = ReaderTextBlock(text: "안녕하세요", rect: .zero)
        let short = ReaderTextBlock(text: "天気", rect: .zero)
        XCTAssertEqual(ReaderTextBlock.sourceLanguage(for: [japanese], hint: "en"), "ja")
        XCTAssertEqual(ReaderTextBlock.sourceLanguage(for: [korean], hint: "ja"), "ko")
        XCTAssertEqual(ReaderTextBlock.sourceLanguage(for: [short], hint: "ja"), "ja")
        let split = [
            ReaderTextBlock(text: "some-", rect: CGRect(x: 0.1, y: 0.1, width: 0.15, height: 0.04)),
            ReaderTextBlock(text: "thing", rect: CGRect(x: 0.1, y: 0.15, width: 0.15, height: 0.04))
        ]
        XCTAssertEqual(ReaderTextBlock.grouped(split).first?.text, "something")
        if #available(iOS 26.4, *) {
            let batch = ReaderTranslationBatch(page: page, source: "ja", blocks: [japanese])
            XCTAssertEqual(batch.configuration.preferredStrategy, .highFidelity)
        }
    }

    @MainActor
    func testBorderStopsMergingAndRubyDoesNotBecomeDialogue() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 500, height: 500)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 500, height: 500))
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 124, width: 500, height: 4))
        }
        let sample = try XCTUnwrap(ReaderImageSample(image: XCTUnwrap(image.cgImage), orientation: .up))
        let top = ReaderTextBlock(text: "天気", rect: CGRect(x: 0.2, y: 0.18, width: 0.14, height: 0.05))
        let ruby = ReaderTextBlock(text: "てんき", rect: CGRect(x: 0.2, y: 0.155, width: 0.12, height: 0.02))
        let bottom = ReaderTextBlock(text: "公園", rect: CGRect(x: 0.2, y: 0.27, width: 0.14, height: 0.05))
        XCTAssertEqual(ReaderTextBlock.grouped([top, ruby, bottom]).map(\.text), ["天気公園"])
        XCTAssertEqual(ReaderTextBlock.grouped([top, ruby, bottom], sample: sample).map(\.text), ["天気", "公園"])
        XCTAssertLessThan(sample.availableRect(around: top.rect, paper: .white).maxY, bottom.rect.minY)
    }

    @MainActor
    func testDenseVerticalAndColoredBalloonsKeepTheirOwnBounds() async throws {
        let size = CGSize(width: 390, height: 520)
        let narrow = CGRect(x: 0.69, y: 0.12, width: 0.07, height: 0.31)
        let neighbor = CGRect(x: 0.59, y: 0.12, width: 0.07, height: 0.31)
        let horizontal = CGRect(x: 0.16, y: 0.64, width: 0.68, height: 0.085)
        let tiny = CGRect(x: 0.16, y: 0.14, width: 0.12, height: 0.05)
        let color = UIColor(red: 1, green: 0.93, blue: 0.80, alpha: 1)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.darkGray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (rect, fill) in [(CGRect(x: 205, y: 24, width: 119, height: 243), color),
                                 (CGRect(x: 23, y: 276, width: 344, height: 153), UIColor.black),
                                 (CGRect(x: 32, y: 39, width: 112, height: 91), UIColor.white)] {
                fill.setFill()
                UIBezierPath(ovalIn: rect).fill()
            }
        }
        let sample = try XCTUnwrap(ReaderImageSample(image: XCTUnwrap(image.cgImage), orientation: .up))
        let texts = ["今天去公园吧。", "能再等一会儿吗？", "好像要下雨了，最好带上雨伞。", String(repeating: "很长的对白", count: 6)]
        let blocks = [narrow, neighbor, horizontal, tiny].enumerated().map { index, rect in
            let paper = sample.paper(at: rect)
            return ReaderTextBlock(text: texts[index], rect: rect, vertical: index < 2, paper: paper,
                                   availableRect: index == 3 ? rect : sample.availableRect(around: rect, paper: paper))
        }
        XCTAssertLessThan(blocks[0].paper.blue, 224)
        XCTAssertTrue(blocks[2].paper.isDark)
        let source = ["今日は公園に行きましょう。", "もう少し待ってくれないか。", "雨が降りそうです。", "長いです。"]
        let lines = zip(source, blocks).map { ReaderTextBlock(text: $0, rect: $1.rect) }
        let translator = ReaderTranslator(recognize: { _, _ in lines }, translate: { _ in blocks })
        let view = UIImageView(image: image)
        let overlay = ReaderTranslationOverlay(frame: view.bounds)
        view.addSubview(overlay)
        overlay.show(page: page, image: image, translator: translator)
        defer { overlay.cancel() }
        for _ in 0..<100 where overlay.subviews.count != 4 { try await Task.sleep(for: .milliseconds(10)) }
        view.layoutIfNeeded()
        let labels = overlay.subviews.compactMap { $0 as? UILabel }
        guard labels.count == 4 else { return XCTFail("Missing translated blocks") }
        XCTAssertLessThanOrEqual(labels[1].frame.maxX, labels[0].frame.minX + 0.5)
        XCTAssertLessThan(labels[0].frame.width, 54)
        XCTAssertEqual(labels[2].textColor, .white)
        XCTAssertTrue(labels.allSatisfy { overlay.bounds.contains($0.frame) })
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(size: size).image { context in
            view.layer.render(in: context.cgContext)
        })
        attachment.name = "Vertical, light, dark and narrow dialogue"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(overlay.handleTap(labels[3].center, image: image))
        XCTAssertEqual((overlay.subviews.last as? UILabel)?.text, texts[3])
        XCTAssertTrue(overlay.handleTap(labels[3].center, image: image))
        XCTAssertEqual(overlay.subviews.count, 4)
    }

    @MainActor
    private func samplePage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1080, height: 1400), format: format).image { context in
            UIColor.lightGray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1080, height: 1400))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 56), .foregroundColor: UIColor.black
            ]
            for (index, text) in ["今日はいい天気ですね。", "一緒に公園に行きましょう。"].enumerated() {
                let rect = CGRect(x: 90, y: 200 + index * 590, width: 900, height: 270)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rect).fill()
                let size = text.size(withAttributes: attributes)
                text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                          withAttributes: attributes)
            }
        }
    }

    @MainActor
    func testDiskCacheSharesOCROnlyAcrossLanguagesAndRejectsReplacedFiles() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "page.png")
        let image = samplePage()
        try XCTUnwrap(image.pngData()).write(to: file)
        let cache = ReaderTranslationCache(directory: root.appending(path: "translations"))
        var recognized = 0
        var translated = 0
        func request(_ language: String) async {
            let translator = ReaderTranslator(recognize: { _, _ in
                recognized += 1
                return [.init(text: "日本語です", rect: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.2))]
            }, translate: { batch in
                translated += 1
                return batch.blocks
            }, disk: cache)
            let request = ReaderTranslationPage(url: file, revision: UUID(), sourceHint: "ja", target: language,
                                                gid: "123", index: 2)
            let done = expectation(description: language)
            translator.request(request, image: image, id: UUID()) { result in
                if case .translated = result {} else { XCTFail("Expected translated page") }
                done.fulfill()
            }
            await fulfillment(of: [done], timeout: 3)
        }
        await request("zh-Hans")
        await request("zh-Hans")
        await request("en")
        XCTAssertEqual(recognized, 1)
        XCTAssertEqual(translated, 2)
        let old = ReaderTranslationPage(url: file, revision: UUID(), sourceHint: "ja", target: "en", gid: "123", index: 2)
        let key = await cache.key(for: old, image: image)
        let replace = UIGraphicsImageRenderer(size: image.size).pngData { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: image.size))
        }
        try replace.write(to: file)
        await request("en")
        XCTAssertEqual(recognized, 2)
        try await cache.clear()
        await cache.save(try XCTUnwrap(key), recognized: [])
        var bytes = await cache.byteCount
        XCTAssertEqual(bytes, 0)
        let privacy = BrowsingSession.shared
        let original = privacy.isPrivate
        defer { privacy.isPrivate = original }
        privacy.isPrivate = true
        await request("zh-Hans")
        bytes = await cache.byteCount
        XCTAssertEqual(bytes, 0)
        XCTAssertEqual(recognized, 3)
    }

    @MainActor
    func testSimultaneousRequestsShareWorkAndCacheByLanguage() async throws {
        let image = samplePage()
        let input = [ReaderTextBlock(text: "朝", rect: .zero)]
        var requests = 0
        let translator = ReaderTranslator(recognize: { _, _ in input }, translate: { batch in
            requests += 1
            return batch.blocks
        })
        let loaded = expectation(description: "two viewers")
        loaded.expectedFulfillmentCount = 2
        for _ in 0..<2 {
            translator.request(page, image: image, id: UUID()) { result in
                XCTAssertEqual(result, .translated(input))
                loaded.fulfill()
            }
        }
        await fulfillment(of: [loaded], timeout: 3)
        var cached: ReaderTranslationResult?
        translator.request(page, image: image, id: UUID()) { cached = $0 }
        XCTAssertEqual(cached, .translated(input))
        XCTAssertEqual(requests, 1)
        let other = ReaderTranslationPage(url: page.url, revision: page.revision, sourceHint: "ja", target: "en")
        let next = expectation(description: "language changed")
        translator.request(other, image: image, id: UUID()) { _ in next.fulfill() }
        await fulfillment(of: [next], timeout: 3)
        XCTAssertEqual(requests, 2)
    }

    @MainActor
    func testCancelledPageCannotReplaceNewTranslationOrRepeatLanguagePrompt() async throws {
        let image = samplePage()
        let translator = ReaderTranslator(recognize: { _, _ in [.init(text: "朝", rect: .zero)] },
                                          translate: { _ in nil })
        let first = UUID()
        translator.request(page, image: image, id: first) { _ in XCTFail("Stale response") }
        for _ in 0..<100 where translator.prompt == nil { try await Task.sleep(for: .milliseconds(10)) }
        let stale = try XCTUnwrap(translator.prompt)
        translator.remove(first, for: page)
        XCTAssertNil(translator.prompt)
        var result: ReaderTranslationResult?
        translator.request(page, image: image, id: UUID()) { result = $0 }
        for _ in 0..<100 where translator.prompt == nil { try await Task.sleep(for: .milliseconds(10)) }
        translator.complete(stale, with: .translated([]))
        XCTAssertNil(result)
        translator.complete(try XCTUnwrap(translator.prompt), with: .failed)
        XCTAssertEqual(result, .failed)
        let done = expectation(description: "no new prompt")
        translator.request(page, image: image, id: UUID()) {
            XCTAssertEqual($0, .failed)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 3)
        XCTAssertNil(translator.prompt)
    }

    @MainActor
    func testOverlayTracksAspectFitImageAndRevealsOriginal() async throws {
        let image = samplePage()
        let block = ReaderTextBlock(text: "今天天气不错。", rect: CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.1))
        let translator = ReaderTranslator(recognize: { _, _ in [block] }, translate: { _ in [block] })
        let overlay = ReaderTranslationOverlay()
        overlay.show(page: page, image: image, translator: translator)
        for _ in 0..<100 where (overlay.subviews.first as? UILabel)?.text != block.text {
            try await Task.sleep(for: .milliseconds(10))
        }
        let label = try XCTUnwrap(overlay.subviews.first as? UILabel)
        XCTAssertEqual(label.text, block.text)
        for size in [CGSize(width: 800, height: 700), CGSize(width: 270, height: 720)] {
            overlay.frame = CGRect(origin: .zero, size: size)
            overlay.layoutIfNeeded()
            let area = ReaderTranslationOverlay.imageRect(for: image.size, in: overlay.bounds)
            XCTAssertTrue(area.contains(label.frame))
            XCTAssertEqual(label.center.x, area.midX, accuracy: 0.5)
            XCTAssertEqual(label.center.y, area.minY + area.height * 0.25, accuracy: 0.5)
            XCTAssertFalse(overlay.handleTap(.zero, image: image))
            XCTAssertEqual(overlay.translation(at: label.center), block.text)
            XCTAssertTrue(overlay.handleTap(label.center, image: image))
            XCTAssertTrue(label.isHidden)
            XCTAssertNil(overlay.translation(at: label.center))
            XCTAssertTrue(overlay.handleTap(label.center, image: image))
            XCTAssertFalse(label.isHidden)
        }
        overlay.cancel()
        XCTAssertTrue(overlay.subviews.isEmpty)
    }

    @MainActor
    func testSamplesDarkAndLightRegionsInDisplayOrder() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 80)).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 40, width: 80, height: 40))
        }
        let sample = try XCTUnwrap(ReaderImageSample(image: XCTUnwrap(image.cgImage), orientation: .up))
        XCTAssertTrue(sample.paper(at: CGRect(x: 0, y: 0, width: 1, height: 0.4)).isDark)
        XCTAssertFalse(sample.paper(at: CGRect(x: 0, y: 0.55, width: 1, height: 0.45)).isDark)
    }

    @MainActor
    func testMissingPageNeverUsesStaleLocalMemoryForOCR() async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let cache = ImageCache.default
        let original = samplePage()
        cache.store(original, forKey: file.cacheKey, toDisk: false)
        defer { cache.removeImage(forKey: file.cacheKey, fromDisk: false) }
        let missing = await ReaderTranslator.cachedImage(file, displayed: nil)
        XCTAssertNil(missing)
        try Data("not an image".utf8).write(to: file)
        let corrupted = await ReaderTranslator.cachedImage(file, displayed: nil)
        XCTAssertNil(corrupted)
        let displayed = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 140)).image { _ in }
        var input: CGSize?
        let translator = ReaderTranslator(recognize: { image, _ in
            input = image.size
            return []
        })
        let done = expectation(description: "Recognize the displayed file revision")
        let local = ReaderTranslationPage(url: file, revision: UUID(), sourceHint: "ja", target: "en")
        translator.request(local, image: displayed, id: UUID()) { _ in done.fulfill() }
        await fulfillment(of: [done], timeout: 3)
        XCTAssertEqual(input, displayed.size)
        XCTAssertEqual(cache.retrieveImageInMemoryCache(forKey: file.cacheKey)?.size, original.size)
    }

    @MainActor
    func testOCRBoundsLargeMemoryOriginalAndPreservesAspectRatio() async throws {
        let url = try XCTUnwrap(URL(string: "https://fixture.invalid/\(UUID().uuidString)"))
        let cache = ImageCache.default
        defer { cache.removeImage(forKey: url.cacheKey, fromDisk: false) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 2048, height: 4096)
        let large = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        cache.store(large, forKey: url.cacheKey, toDisk: false)
        let thumbnail = await ReaderTranslator.cachedImage(url, displayed: nil)
        let pixels = try XCTUnwrap(thumbnail?.cgImage)
        XCTAssertEqual(pixels.height, 3072)
        XCTAssertEqual(pixels.width, 1536)
        XCTAssertEqual(cache.retrieveImageInMemoryCache(forKey: url.cacheKey)?.cgImage?.height, 4096)
        let rotated = UIImage(cgImage: try XCTUnwrap(large.cgImage), scale: 2, orientation: .left)
        cache.store(rotated, forKey: url.cacheKey, toDisk: false)
        let scaled = await ReaderTranslator.cachedImage(url, displayed: nil)
        let rotatedThumbnail = try XCTUnwrap(scaled)
        XCTAssertEqual(rotatedThumbnail.size.width * rotatedThumbnail.scale, 3072)
        XCTAssertEqual(rotatedThumbnail.size.height * rotatedThumbnail.scale, 1536)
        let smaller = samplePage()
        cache.store(smaller, forKey: url.cacheKey, toDisk: false)
        let noUpgrade = await ReaderTranslator.cachedImage(url, displayed: thumbnail)
        XCTAssertNil(noUpgrade)
        let unchanged = await ReaderTranslator.cachedImage(url, displayed: nil)
        XCTAssertTrue(unchanged === smaller)
    }

    @MainActor
    func testClearingTranslationCacheDuringRecognitionDoesNotRepopulateIt() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = ReaderTranslationCache(directory: root)
        let image = samplePage()
        let page = ReaderTranslationPage(url: self.page.url, revision: UUID(), sourceHint: "ja",
                                         target: "en", gid: "123", index: 1)
        let started = expectation(description: "First recognition started")
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var recognitions = 0
        let translator = ReaderTranslator(recognize: { _, _ in
            recognitions += 1
            if recognitions == 1 {
                started.fulfill()
                for await _ in gate { break }
            }
            return []
        }, disk: disk)
        let done = expectation(description: "Visible callback survives the purge")
        translator.request(page, image: image, id: UUID()) { _ in done.fulfill() }
        await fulfillment(of: [started], timeout: 3)
        let queued = ReaderTranslationPage(url: self.page.url, revision: UUID(), sourceHint: "ja",
                                          target: "en", gid: "123", index: 2)
        let queuedDone = expectation(description: "Queued callback survives the purge")
        translator.request(queued, image: image, id: UUID()) { _ in queuedDone.fulfill() }
        try await disk.clear()
        translator.purge()
        release.finish()
        await fulfillment(of: [done, queuedDone], timeout: 3)
        let bytes = await disk.byteCount
        XCTAssertEqual(bytes, 0)
        let refreshed = expectation(description: "Recognize again after clearing")
        translator.request(page, image: image, id: UUID()) { _ in refreshed.fulfill() }
        await fulfillment(of: [refreshed], timeout: 3)
        XCTAssertEqual(recognitions, 3)
        let newBytes = await disk.byteCount
        XCTAssertGreaterThan(newBytes, 0)
        var cached: ReaderTranslationResult?
        translator.request(page, image: image, id: UUID()) { cached = $0 }
        XCTAssertEqual(cached, .noText)
    }

    @MainActor
    func testRecognitionUsesLocalOriginalWhenItAddsDetail() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let original = samplePage()
        try XCTUnwrap(original.pngData()).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let small = UIGraphicsImageRenderer(size: CGSize(width: 108, height: 140)).image { _ in
            original.draw(in: CGRect(x: 0, y: 0, width: 108, height: 140))
        }
        let detailed = await ReaderTranslator.cachedImage(url, displayed: small)
        XCTAssertEqual(detailed?.cgImage?.height, 1400)
        let noUpgrade = await ReaderTranslator.cachedImage(url, displayed: original)
        XCTAssertNil(noUpgrade)
    }

    @MainActor
    func testSwitchingModesOnAlreadyLoadedPageReusesImageAndClearsOverlay() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try XCTUnwrap(samplePage().pngData()).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let input = ReaderTextBlock(text: "公園", rect: .init(x: 0.2, y: 0.2, width: 0.4, height: 0.1))
        let translator = ReaderTranslator(recognize: { _, _ in [input] }, translate: { batch in
            [ReaderTextBlock(text: batch.page.target == "en" ? "Park" : "公园", rect: input.rect)]
        })
        let slot = ReadingImageSlotView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        defer { slot.reset() }
        let loaded = expectation(description: "image loaded once")
        loaded.assertForOverFulfill = true
        func configure(target: String?) {
            let translation = target.map {
                ReaderTranslationPage(url: url, revision: page.revision, sourceHint: "ja", target: $0)
            }
            slot.configure(
                model: .init(index: 1, imageURL: url, originalImageURL: nil, loadingState: .idle,
                             enablesLiveText: false, translation: translation),
                translator: translator, backgroundColor: .black, targetPixelSize: slot.bounds.size,
                retryAction: { _ in }, loadSucceededAction: { _ in loaded.fulfill() },
                loadFailedAction: { _, _ in XCTFail("Unexpected image failure") }, imageAspectChangedAction: { _, _ in }
            )
        }
        func overlay() -> ReaderTranslationOverlay? {
            slot.subviews.flatMap(\.subviews).compactMap { $0 as? ReaderTranslationOverlay }.first
        }
        configure(target: nil)
        await fulfillment(of: [loaded], timeout: 5)
        XCTAssertNil(overlay())
        for (target, text) in [("zh-Hans", "公园"), ("en", "Park")] {
            configure(target: target)
            configure(target: target)
            for _ in 0..<100 where (overlay()?.subviews.first as? UILabel)?.text != text {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual((overlay()?.subviews.first as? UILabel)?.text, text)
            XCTAssertNil(slot.imageLoadRequestGate.activeRequestID)
        }
        configure(target: nil)
        XCTAssertNil(overlay())
    }

    #if !targetEnvironment(simulator)
    @MainActor
    func testVerticalJapaneseOnDevice() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 780, height: 1010), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 780, height: 1010))
            for (column, text) in ["今日は公園に", "行きましょう"].enumerated() {
                for (row, character) in text.enumerated() {
                    String(character).draw(at: CGPoint(x: 460 - column * 110, y: 120 + row * 85),
                                           withAttributes: [.font: UIFont.systemFont(ofSize: 78),
                                                            .foregroundColor: UIColor.black])
                }
            }
        }
        let blocks = try await ReaderTextBlock.recognize(image, hint: "ja")
        XCTAssertTrue(blocks.contains { $0.text.contains("公園に行") }, "\(blocks)")
    }

    @MainActor
    func testJapaneseRecognitionOnDevice() async throws {
        let blocks = try await ReaderTextBlock.recognize(samplePage(), hint: "ja")
        XCTAssertTrue(blocks.contains { $0.text.contains("天気") && $0.rect.midY < 0.5 })
        XCTAssertTrue(blocks.contains { $0.text.contains("公園") && $0.rect.midY > 0.5 })
    }

    @MainActor
    func testJapaneseToChineseOverlayOnDevice() async throws {
        let image = samplePage()
        let blocks = try await ReaderTextBlock.recognize(image, hint: "ja")
        let batch = ReaderTranslationBatch(page: page, source: "ja", blocks: blocks)
        guard let translated = try await ReaderTranslator.translateInstalled(batch) else {
            throw XCTSkip("Japanese to Simplified Chinese requires language download approval")
        }
        XCTAssertTrue(translated.contains { $0.text.contains("天气") })
        XCTAssertTrue(translated.contains { $0.text.contains("公园") })
        let translator = ReaderTranslator(recognize: { _, _ in blocks }, translate: { _ in translated })
        let view = UIImageView(image: image)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 650)
        view.contentMode = .scaleAspectFit
        let overlay = ReaderTranslationOverlay(frame: view.bounds)
        view.addSubview(overlay)
        overlay.show(page: page, image: image, translator: translator)
        for _ in 0..<100 where overlay.subviews.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        view.layoutIfNeeded()
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: view.bounds).image { context in
            view.layer.render(in: context.cgContext)
        })
        attachment.name = "Japanese to Chinese overlay"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    #endif
}
