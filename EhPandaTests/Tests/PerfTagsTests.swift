//
//  PerfTagsTests.swift
//  EhPandaTests
//

import CoreFoundation
import Foundation
import SwiftUI
import XCTest
@testable import EhPanda

final class PerfTagsTests: XCTestCase {
    private static func translations(count: Int) -> [String: TagTranslation] {
        let namespaces: [TagNamespace] = [.artist, .group, .parody, .character]
        let names = ["blue sky", "paper moon", "sunrise", "night sky"]
        let values = ["蓝天", "月光 **夜**", "日の出", "星空"]
        var result = [String: TagTranslation](minimumCapacity: count)
        for index in 0..<count {
            let namespace = namespaces[index % namespaces.count]
            let kind = (index / namespaces.count) % names.count
            let key = "\(names[kind]) \(index)"
            let value = "\(values[kind]) \(index)"
            result[namespace.rawValue + key] = .init(namespace: namespace, key: key, value: value)
        }
        return result
    }

    func testLargeSearchMatchesSerialRanking() async {
        var tags = Self.translations(count: 12_289)
        let first = TagTranslation(namespace: .artist, key: "café", value: "Coffee")
        tags["first"] = first
        tags["duplicate"] = .init(namespace: .artist, key: first.key, value: "珈琲")
        tags["other"] = .init(namespace: .artist, key: "café noir", value: "黒")
        tags["phrase"] = .init(namespace: .other, key: "rare moon", value: "月")

        for (text, limit) in [
            ("a:", 5), ("a:CAFE\u{301}", 2), ("group：月光", 3), ("日の出", 5),
            (#"l:english$ -A:"blue s"#, 5), ("rare moon", 5), ("sky", 16),
            ("missing", 5), ("a:finished$", 5), ("sky", 0), ("sky", 17)
        ] {
            let expected = TagSuggestionEngine.suggestions(for: text, translations: tags, maximumCount: limit)
            let matches = await TagSuggestionEngine.matches(for: text, translations: tags, maximumCount: limit)
            XCTAssertEqual(matches, expected, text)
        }

        let duplicates = await TagSuggestionEngine.matches(for: "café", translations: tags, maximumCount: 2)
        XCTAssertEqual(duplicates.map(\.tag.key), ["café"])
        let suffixes = await TagSuggestionEngine.matches(for: "rare moon", translations: tags, maximumCount: 5)
        XCTAssertEqual(suffixes.map(\.originalKeyword), ["rare moon", "moon", "moon", "moon", "moon"])
    }

    func testRankingAndTranslatedCompletion() throws {
        let both = TagTranslation(namespace: .artist, key: "moon", value: "MOON")
        let translated = TagTranslation(namespace: .artist, key: "full moon", value: "満月 **夜空**")
        let tags = ["both": both, "translated": translated]
        let results = TagSuggestionEngine.suggestions(for: "moon", translations: tags)
        XCTAssertEqual(results.map(\.tag), [both, translated])
        XCTAssertEqual(results.first?.weight, 12.5)
        let match = try XCTUnwrap(TagSuggestionEngine.suggestions(for: "title -a：夜空", translations: tags).first)
        XCTAssertEqual(match.originalKeyword, "-a:夜空")
        XCTAssertEqual(TagSuggestionEngine.completing("title -a：夜空", with: match), #"title -a:"full moon$" "#)
        XCTAssertEqual(TagSuggestionEngine.completing("title -a:月", with: match), "title -a:月")
    }

    func testCancelledSearchReturnsNoSuggestions() async {
        let tags = Self.translations(count: 8_192)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await TagSuggestionEngine.matches(for: "sky", translations: tags, maximumCount: 5)
        }
        let matches = await task.value
        XCTAssertTrue(matches.isEmpty)
    }

    func testLookupKeepsCurrentTranslationAndColonRules() {
        let tag = TagTranslation(namespace: .artist, key: "name", value: "名前 **別名**")
        var translator = TagTranslator(translations: ["artistname": tag, "a:b:c": tag, "name": tag])
        for word in ["artist:name", ":artist::name:"] {
            XCTAssertEqual(translator.lookup(word: word, returnOriginal: false).0, "artist:" + tag.displayValue)
        }
        for word in ["name", "a:b:c"] {
            XCTAssertEqual(translator.lookup(word: word, returnOriginal: false).0, tag.displayValue)
        }
        XCTAssertNil(translator.lookup(word: "artist:", returnOriginal: false).1)
        XCTAssertNil(translator.lookup(word: "artist:name", returnOriginal: true).1)

        let revision = translator.renderRevision
        let replacement = TagTranslation(namespace: .artist, key: "name", value: "新名", description: "new")
        translator.translations["artistname"] = replacement
        XCTAssertEqual(translator.renderRevision, revision)
        let result = translator.lookup(word: "artist:name", returnOriginal: false)
        XCTAssertEqual(result.0, "artist:新名")
        XCTAssertEqual(result.1, replacement)
        translator.hasCustomTranslations = true
        XCTAssertNotEqual(translator.renderRevision, revision)
    }

    func testLookupPreservesExactMarkdownBytesAndMetadata() {
        var translator = TagTranslator()
        for (index, text) in ["café", "cafe\u{301}", "café", String(repeating: "長", count: 400)].enumerated() {
            let tag = TagTranslation(namespace: .group, key: "one", value: text, description: "\(index)")
            translator.translations["groupone"] = tag
            let result = translator.lookup(word: "group:one", returnOriginal: false)
            XCTAssertEqual(Array(result.0.utf8), Array(("group:" + tag.displayValue).utf8))
            XCTAssertEqual(result.1?.description, tag.description)
        }
    }


    func testTagMarkdownKeepsFirstTopLevelTextAndValidImage() {
        let image = "https://example.com/cover.png"
        let other = "https://example.com/other.png"
        let cases: [(String, String?, String?)] = [
            ("", nil, nil), ("**bold**", nil, nil), ("# Header\n\nBody", "Body", nil),
            ("fish &amp; chips", "fish & chips", nil), ("# Header\n\n\u{60}code\u{60} next", " next", nil),
            ("[name](\(image))", nil, nil), ("  one **two** three", "one ", nil),
            ("![cover](\(image))", nil, image), ("![invalid](relative)星![cover](\(image))", "星", image),
            ("![title](relative \"\(image)\")", nil, image),
            ("日本語![img](\(image))\n\n![two](\(other))", "日本語", image),
            ("*![inner](\(image))*", nil, nil), ("![x][ref]\n\n[ref]: \(other)", nil, other),
            ("cafe\u{301}", "cafe\u{301}", nil), ("café", "café", nil),
            ("海\u{1F30A} &amp; sky", "海\u{1F30A} & sky", nil)
        ]
        for (markdown, first, url) in cases + cases.reversed() {
            let tag = TagTranslation(namespace: .artist, key: "one", value: markdown)
            XCTAssertEqual(tag.valuePlainText, first, markdown)
            XCTAssertEqual(Array(tag.displayValue.utf8), Array((first ?? markdown).utf8), markdown)
            XCTAssertEqual(tag.valueImageURL?.absoluteString, url, markdown)
        }
        let tag = TagTranslation(namespace: .parody, key: "", value: "text",
                                 description: "A **b** c\n\n![x](\(image))![y](\(other))",
                                 linksString: "[1](\(other))\n\n[2](\(image))")
        XCTAssertEqual(tag.descriptionPlainText, "A  c")
        XCTAssertEqual(tag.descriptionImageURLs.map(\.absoluteString), [image, other])
        XCTAssertEqual(tag.links.map(\.absoluteString), [other, image])
    }

    func testTagLimitsAndEmojiScalars() throws {
        let (books, _) = Self.taggedList(count: 8, vocabulary: 128, revision: 1, images: false)
        var book = try XCTUnwrap(books.first)
        for tags in [[], book.tags, books.flatMap(\.tags)] {
            book.tags = tags
            let all = tags.flatMap(\.contents)
            for limit in [-1, 0, 1, 2, 3, 10, all.count, all.count + 1, Int.max] {
                XCTAssertEqual(book.tagContents(maximum: limit), limit > 0 ? Array(all.prefix(limit)) : all)
            }
        }
        for label in ["", "東京", "a\u{1F342}b", "1\u{FE0F}\u{20E3}", "cafe\u{301}", "\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}"] {
            let reference = label.unicodeScalars.filter { !$0.properties.isEmojiPresentation }.reduce("") { $0 + String($1) }
            XCTAssertEqual(Array(label.emojisRipped.utf8), Array(reference.utf8))
        }
    }

    #if !PERF_BASELINE
    @MainActor
    func testTagWidthsTrackFontAndEviction() {
        var widths = GalleryThumbnailCell.TagWidths()
        let labels = ["雨", "café", "cafe\u{301}", "sky", "海\u{1F30A}", String(repeating: "長", count: 48)]
        for size in [11.0, 23.0, 11.0] {
            let font = UIFont.boldSystemFont(ofSize: size)
            for label in labels + labels + (0..<514).map(String.init) + labels {
                let actual = widths.width(of: label, font: font)
                // Core Text can return sub-micropoint differences on consecutive calls.
                let expected = (label as NSString).size(withAttributes: [.font: font]).width
                XCTAssertEqual(actual, expected, accuracy: 0.000001)
                XCTAssertEqual(ceil(actual), ceil(expected))
            }
        }
    }
    #endif

    func testLabelCacheHandlesConcurrentReplacementAndEviction() async {
        let valid = await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    for step in 0..<700 {
                        let i = (worker * 113 + step) % 611
                        let text = "Title \(i) "
                        let image = "https://example.com/\(i).jpg"
                        let tag = TagTranslation(namespace: .group, key: "one", value: text + "![x](\(image))")
                        guard tag.valueImageURL?.absoluteString == image, tag.displayValue == text else { return false }
                    }
                    return true
                }
            }
            for await result in group where !result { return false }
            return true
        }
        XCTAssertTrue(valid)
    }

    private static func taggedList(
        count: Int, vocabulary: Int, revision: Int, images: Bool
    ) -> ([Gallery], TagTranslator) {
        let words = ["水彩", "晴れ **空**", "Blue &amp; jade", "銀河", "cafe\u{301}", "秋\u{1F342}", "海", "cloud"]
        var translations = [String: TagTranslation]()
        for i in 0..<vocabulary {
            let key = "word \(i)"
            var value = "\(words[i % words.count]) \(revision)-\(i)"
            if images && i.isMultiple(of: 5) { value += " ![sample](https://example.com/\(i).png)" }
            translations["artist" + key] = .init(namespace: .artist, key: key, value: value)
        }
        var books = [Gallery]()
        for i in 0..<count {
            let contents = (0..<(1 + i % 12)).map { j in
                GalleryTag.Content(rawNamespace: "artist", text: "word \((i * 13 + j) % vocabulary)",
                                   isVotedUp: false, isVotedDown: false, textColor: nil, backgroundColor: nil)
            }
            let tags = [GalleryTag(rawNamespace: "artist", contents: contents)]
            books.append(Gallery(gid: String(8200000 + i), token: "fixture", title: "Vol. \(i) / 作品 \(i % 7)",
                                 rating: 4, tags: tags, category: .manga, pageCount: 40, postedDate: .distantPast,
                                 coverURL: nil, galleryURL: nil))
        }
        return (books, TagTranslator(translations: translations))
    }

    @MainActor
    func testLayoutBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        var setting = Setting()
        setting.listDisplayMode = .waterfall
        setting.enablesTagsExtension = true
        setting.translatesTags = true
        setting.showsTagsInList = true
        for (name, vocabulary, images) in [("shared", 96, false), ("images", 96, true), ("distinct", 4160, false)] {
            setting.showsImagesInTags = images
            var samples = [Double]()
            var sums = [Int]()
            for pass in 0...5 {
                let (books, translator) = Self.taggedList(count: 320, vocabulary: vocabulary,
                                                         revision: pass, images: images)
                let start = CACurrentMediaTime()
                var checksum = 0
                for (index, book) in books.enumerated() {
                    let height = GalleryThumbnailCell.informationHeight(
                        gallery: book, setting: setting, availableWidth: CGFloat(108 + index % 7 * 22),
                        translateAction: { translator.lookup(word: $0, returnOriginal: false) }
                    )
                    checksum += Int(height) * (index + 1)
                }
                if pass > 0 {
                    samples.append((CACurrentMediaTime() - start) * 1000)
                    sums.append(checksum)
                }
            }
            XCTAssertTrue(sums.allSatisfy { $0 > 0 })
            print("EH_PERF TagHeight \(name) n=320 median_ms=\(samples.sorted()[2]) checksum=\(sums.reduce(0, +))"
                  + " samples_ms=\(samples)")
        }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func collection(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180, !list.visibleCells.isEmpty {
                return list
            }
            for child in view.subviews {
                if let list = collection(in: child) { return list }
            }
            return nil
        }
        // Only local text, no URL-bearing images in the hosted view.
        setting.showsImagesInTags = false
        for mode in [ListDisplayMode.waterfall, .detail] {
            setting.listDisplayMode = mode
            var mounting = [Double]()
            var scrolling = [Double]()
            for pass in 0...5 {
                let (books, translator) = Self.taggedList(count: 180, vocabulary: 128,
                                                         revision: 10 + pass, images: false)
                let start = CACurrentMediaTime()
                let host = UIHostingController(rootView: GenericList(
                    galleries: books, setting: setting, translationRevision: translator.renderRevision,
                    pageNumber: nil, loadingState: .idle, footerLoadingState: .idle,
                    translateAction: { translator.lookup(word: $0, returnOriginal: false) }
                ))
                window.rootViewController = host
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                while collection(in: host.view) == nil && CACurrentMediaTime() - start < 8 {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let list = try XCTUnwrap(collection(in: host.view))
                let ready = CACurrentMediaTime()
                let count = (0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }
                XCTAssertEqual(count, books.count)
                XCTAssertTrue(list.indexPathsForVisibleItems.contains { $0.item == 0 })
                let offsets = [1, 2, 3, 5, 3, 1, 0].map { CGFloat($0) * list.bounds.height }
                let begin = CACurrentMediaTime()
                var maxItem = 0
                for offset in offsets {
                    list.setContentOffset(CGPoint(x: 0, y: offset - list.adjustedContentInset.top), animated: false)
                    list.layoutIfNeeded()
                    maxItem = max(maxItem, list.indexPathsForVisibleItems.map(\.item).max() ?? 0)
                }
                let finish = CACurrentMediaTime()
                XCTAssertGreaterThan(maxItem, 8)
                XCTAssertTrue(list.indexPathsForVisibleItems.contains { $0.item == 0 })
                if pass > 0 {
                    mounting.append((ready - start) * 1000)
                    scrolling.append((finish - begin) * 1000)
                }
                window.rootViewController = nil
                try await Task.sleep(for: .milliseconds(100))
            }
            for (action, samples) in [("mount", mounting), ("scroll", scrolling)] {
                print("EH_PERF TagList \(mode) \(action) n=180 median_ms=\(samples.sorted()[2]) samples_ms=\(samples)")
            }
        }
    }

    @MainActor
    func testRelayoutBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let (books, translator) = Self.taggedList(count: 384, vocabulary: 128, revision: 1, images: false)
        var setting = Setting()
        setting.listDisplayMode = .waterfall
        setting.enablesTagsExtension = true
        setting.translatesTags = true
        setting.showsTagsInList = true
        setting.showsImagesInTags = false
        let grid = PerfGridFixture(galleries: 0)
        var calls = 0
        grid.load(galleries: books.count) { identifier, width in
            guard case .gallery(let gid) = identifier, let index = Int(gid) else { return 0 }
            calls += 1
            return GalleryThumbnailCell.informationHeight(
                gallery: books[index], setting: setting, availableWidth: width,
                translateAction: { translator.lookup(word: $0, returnOriginal: false) }
            )
        }
        let original = grid.layout.collectionViewContentSize.height
        XCTAssertGreaterThan(original, 0)
        for resize in [false, true] {
            var samples = [Double]()
            var checksum = 0
            var providerCalls = 0
            for pass in 0...5 {
                calls = 0
                let start = CACurrentMediaTime()
                var heights = [CGFloat]()
                for step in 0..<6 {
                    if resize {
                        grid.collectionView.bounds.size.width = step.isMultiple(of: 2) ? 438 : 712
                    } else {
                        grid.layout.contentHeaderHeight = step.isMultiple(of: 2) ? 108 : 0
                    }
                    grid.layout.prepare()
                    heights.append(grid.layout.collectionViewContentSize.height)
                }
                let finish = CACurrentMediaTime()
                if !resize {
                    for (step, height) in heights.enumerated() {
                        XCTAssertEqual(height, original + (step.isMultiple(of: 2) ? 108 : 0), accuracy: 0.1)
                    }
                }
                if pass > 0 {
                    samples.append((finish - start) * 1000)
                    checksum += heights.reduce(0) { $0 + Int($1) }
                    providerCalls += calls
                }
            }
            print("EH_PERF TagReflow resize=\(resize) n=384 steps=6 median_ms=\(samples.sorted()[2]) "
                  + "checksum=\(checksum) samples_ms=\(samples) provider_calls=\(providerCalls)")
        }
    }

    @MainActor
    func testMenuScrollBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func collection(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180, !list.visibleCells.isEmpty {
                return list
            }
            for child in view.subviews {
                if let list = collection(in: child) { return list }
            }
            return nil
        }
        let (books, translator) = Self.taggedList(count: 384, vocabulary: 128, revision: 1, images: false)
        for mode in ["plain", "tags", "actions"] {
            var setting = Setting()
            setting.listDisplayMode = .detail
            setting.enablesTagsExtension = true
            setting.translatesTags = true
            setting.showsTagsInList = mode != "plain"
            setting.showsImagesInTags = false
            let menu: GalleryContextMenuConfiguration = mode == "actions"
                ? .downloadsOnly(user: .init(), setting: setting, blurRadius: 0, tagTranslator: translator)
                : .standard(user: .init(), setting: setting, blurRadius: 0, tagTranslator: translator)
            let actions = [
                GalleryListAction(title: "Resume", systemImage: "play", role: .normal,
                                  edge: .leading, tint: .accent, action: {}),
                GalleryListAction(title: "Remove", systemImage: "trash", role: .destructive,
                                  edge: .trailing, tint: .red, action: {})
            ]
            var mounting = [Double]()
            var scrolling = [Double]()
            var visits = [Int]()
            for pass in 0...5 {
                let start = CACurrentMediaTime()
                let host = UIHostingController(rootView: GenericList(
                    galleries: books, setting: setting, translationRevision: translator.renderRevision,
                    actionsProvider: mode == "actions" ? { _ in actions } : nil,
                    pageNumber: nil, loadingState: .idle, footerLoadingState: .idle,
                    translateAction: { translator.lookup(word: $0, returnOriginal: false) }
                ).environment(\.galleryContextMenuConfiguration, menu))
                window.rootViewController = host
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                while collection(in: host.view) == nil && CACurrentMediaTime() - start < 8 {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let list = try XCTUnwrap(collection(in: host.view))
                let ready = CACurrentMediaTime()
                XCTAssertEqual(list.numberOfItems(inSection: 0), books.count)
                let initialHeight = list.cellForItem(at: IndexPath(item: 0, section: 0))?.bounds.height
                let offsets = [1, 2, 3, 5, 9, 16, 32, 16, 9, 5, 2, 0].map { CGFloat($0) * list.bounds.height }
                let begin = CACurrentMediaTime()
                var maxItem = 0
                for offset in offsets {
                    list.setContentOffset(CGPoint(x: 0, y: offset - list.adjustedContentInset.top), animated: false)
                    list.layoutIfNeeded()
                    maxItem = max(maxItem, list.indexPathsForVisibleItems.map(\.item).max() ?? 0)
                }
                let finish = CACurrentMediaTime()
                XCTAssertGreaterThan(maxItem, 50)
                let finalHeight = try XCTUnwrap(list.cellForItem(at: IndexPath(item: 0, section: 0))?.bounds.height)
                XCTAssertEqual(try XCTUnwrap(initialHeight), finalHeight, accuracy: 1)
                if pass > 0 {
                    mounting.append((ready - start) * 1000)
                    scrolling.append((finish - begin) * 1000)
                    visits.append(maxItem)
                }
                window.rootViewController = nil
                try await Task.sleep(for: .milliseconds(90))
            }
            for (action, samples) in [("mount", mounting), ("scroll12", scrolling)] {
                print("EH_PERF TagMenu \(mode) \(action) n=384 median_ms=\(samples.sorted()[2]) "
                      + "samples_ms=\(samples) deepest=\(visits)")
            }
        }
    }

    func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1", "Set EH_PERF=1")
        let tags = Self.translations(count: 16_385)
        let translator = TagTranslator(translations: tags)
        let queries = ["sky", "moon 14", "星空", "日の出", "a:", "title -g:蓝天", "absent"]
        let words = Self.translations(count: 256).values.map { $0.namespace.rawValue + ":" + $0.key }.sorted()

        func checksum(_ text: String, _ previous: UInt64) -> UInt64 {
            text.utf8.reduce(previous) { ($0 &* 31) &+ UInt64($1) }
        }

        func completion() async -> UInt64 {
            var sum: UInt64 = 0
            for query in queries {
                let matches = await TagSuggestionEngine.matches(for: query, translations: tags, maximumCount: 5)
                for match in matches {
                    sum = checksum(match.id, checksum(match.originalKeyword, sum)) &+ UInt64(match.weight.bitPattern)
                }
            }
            return sum
        }

        func lookup() -> UInt64 {
            var sum: UInt64 = 0
            for _ in 0..<16 {
                for word in words {
                    sum = checksum(translator.lookup(word: word, returnOriginal: false).0, sum)
                }
            }
            return sum
        }

        let expectedCompletion = await completion()
        let expectedLookup = lookup()
        XCTAssertNotEqual(expectedCompletion, 0)
        XCTAssertNotEqual(expectedLookup, 0)
        var completionTimes = [Double]()
        var lookupTimes = [Double]()
        for _ in 0..<7 {
            let start = CFAbsoluteTimeGetCurrent()
            let completionSum = await completion()
            let middle = CFAbsoluteTimeGetCurrent()
            let lookupSum = lookup()
            let end = CFAbsoluteTimeGetCurrent()
            completionTimes.append((middle - start) * 1000)
            lookupTimes.append((end - middle) * 1000)
            XCTAssertEqual(completionSum, expectedCompletion)
            XCTAssertEqual(lookupSum, expectedLookup)
        }
        print("EH_PERF Tags completion samples=7 median_ms=\(completionTimes.sorted()[3]) checksum=\(expectedCompletion)")
        print("EH_PERF Tags lookup samples=7 median_ms=\(lookupTimes.sorted()[3]) checksum=\(expectedLookup)")
    }
}
